# Security hardening log

This is my running log of the security work on the token service: what I changed, why, how I tested it, and what's still open. It started Docker-only; the later steps are on Kubernetes (a local kind cluster). One change at a time, each on its own branch and merged only when CI passes.

I used Claude to help draft some of the code, tests and docs. I reviewed every change, ran the tests myself, and made the calls on what to fix and in which order.

*Last updated: 13 December 2026*

## Where things stand

- **Step 1 – secrets and closed ports:** done, merged
- **Step 2 – token lifetime cap:** done, merged
- **Step 2b – network isolation:** done on Kubernetes with NetworkPolicies; a service mesh (Istio) would go further, skipped on purpose (see below)
- **Step 3 – JWT auth for callers:** done, merged
- **Step 4 – non-root containers, multi-stage images:** done (distroless Go image, uid 65532; Python uid 10001)
- **Step 5 – least-privilege DB user:** done (`token_api`, read-only, in the review fixes)
- **Kubernetes – restricted pods, NetworkPolicies:** done (Step 2b's goal, reached on Kubernetes)
- **QA review fixes:** done for the high and medium findings (see below)
- **Supply chain – images:** done. Pinned base images, blocking scans, signed images by digest enforced by Kyverno (see below and [IMAGES.md](IMAGES.md))
- **Per-client grants, hashed token records, audit retries (review F-01, F-02, F-04, F-10, F-11):** done (see below)

## What I started with

The service has two parts. A Python (FastAPI) API looks up a user's permissions in Postgres and, if the user exists, asks a Go gRPC service to mint a token. The Go service stores the token in Redis with an expiry. Everything ran on one flat Docker network.

When I went through it, these were the problems that mattered most:

- The Postgres password was `postgres`, hardcoded in the compose file and as a default in the Python code. Redis had no password at all.
- Every internal port was published on the host: Postgres, Redis, gRPC, metrics, OTLP, Jaeger and Prometheus.
- The caller decided how long a token lived. A lifetime of 0, which is also what you get if you leave the field out, meant the token **never expired**.
- `POST /token` had no authentication. Anyone who could reach port 8000 could get a token for any existing user.
- Containers ran as root from `:latest` images, and the API connected to Postgres as the superuser.

I tackled them in that order: first what anyone on the network could reach, then tokens that could live forever, then who's allowed to ask for tokens.

## Step 1 – Secrets and closed ports

**Branch:** `step1-secrets-and-ports`

I added `scripts/init-secrets.sh`, which generates random passwords into a `secrets/` folder. That folder is git-ignored, so passwords can't end up in the repo. The containers read them as Docker secrets instead of environment variables. Postgres uses `POSTGRES_PASSWORD_FILE`, Redis gets its password from a mounted config file, and the two services get a *path* to the password rather than the value. I also removed every published port except the API on 8000, and bound the Jaeger and Prometheus UIs to `127.0.0.1` so they're only reachable from my machine.

A few choices worth explaining:

- **Files instead of environment variables.** Environment variables leak easily: they show up in `docker inspect`, process listings and crash dumps.
- **The Redis password goes in a config file**, not `--requirepass`, because command-line arguments are visible in `ps`.
- **The secret files are `644` and the folder is `700`.** Outside Swarm, Compose mounts secret files with their host permissions, and Postgres and Redis run as their own users inside the container, so they need to be able to read them. The `700` folder still keeps other host users out.
- **Passwords are hex** (`openssl rand -hex 32`), because base64 characters like `/` and `+` break connection URLs.
- I had to run **`docker compose down -v` once**, because Postgres only sets its password the first time it initialises, and the old volume still had `postgres`.

**How I tested it.** Only 8000 shows as public in `docker compose ps`, with the two UIs on `127.0.0.1`. `nc` to Postgres and Redis from the host is refused. `redis-cli PING` without the password gets `NOAUTH`. The normal token flow for alice still works. `git status` never shows `secrets/`.

**Gotcha:** CI calls the secrets script, so git has to store it as executable. It's worth checking `git ls-files -s scripts/init-secrets.sh` shows `100755` before pushing. I later switched CI to `bash scripts/init-secrets.sh` so it doesn't depend on that at all.

## Step 2 – Capping token lifetime

**Branch:** `step2-token-ttl`

The Go service passed the caller's `ttl_seconds` straight into Redis `SET`, and in Redis an expiry of 0 means "keep forever". I moved the decision to the server, in a small package of its own (`golang-service/internal/tokenpolicy`):

- 0 or not set → 15 minutes
- 60 to 3600 seconds → used as requested
- anything else → refused with `InvalidArgument`

I chose to **refuse** bad values rather than quietly cap them. A caller asking for a week-long token is either buggy or malicious, and an explicit error shows up in the logs and in `tokens_minted_total{status="rejected"}`. While I was in there, I also fixed the unchecked `crypto/rand.Read`: if the random source ever failed, the old code would have handed out a predictable token. The Python API asks for 3600, so nothing changed for normal use.

**How I tested it.** Seven unit tests cover 0, the minimum, the maximum, just below, just above, negative and a huge value. Against the running stack, calling the Go service directly with `grpcurl`: 0 gives a token, 99999 and -1 are refused, and `redis-cli TTL` on a new token shows 900 or less (before the fix it was -1). CI runs `go test` now too.

**Gotcha:** the first CI run for this branch failed with `init-secrets.sh: No such file or directory`. I'd created the Step 2 branch before Step 1 was merged, so the new CI file called a script that wasn't on the branch yet. I fixed it by merging Step 1 first and rebasing Step 2 on top. Lesson: always start a new step from an up-to-date `main`.

## Something I found along the way – the Go service trusts anyone

While testing Step 2, I minted a token for `test@example.com`, a user that doesn't exist. That's because the Go service doesn't check users at all: the API does that before calling it. My test skipped the API and called the Go service directly from inside the Docker network. Through the API, the same request correctly gets a 404.

So any container on that network (Jaeger, Prometheus, the collector) could mint tokens for anyone if it were compromised. I prepared a fix, **Step 2b**: separate Docker networks, plus making the Go service accept gRPC only on the network it shares with the API. Port isolation alone isn't enough, because Prometheus has to share a network with the Go service to scrape it. I've **deferred** 2b for now to get caller authentication in first. The risk needs an attacker who already controls a container, but it's still open. Longer term, mTLS between the API and the Go service is the proper fix.

### Could Istio fix 2b? Yes, on Kubernetes. I skipped it on purpose.

On Kubernetes I closed the hole with NetworkPolicies: only API pods can reach the Go service's gRPC port. That works on IP addresses and labels. Istio would close it with identity instead, which is stronger:

- Every pod gets a cryptographic identity from its ServiceAccount (`spiffe://cluster.local/ns/token-service/sa/token-service-api`), and Istio's proxies talk mTLS to each other. With a `PeerAuthentication` in `STRICT` mode, all traffic in the namespace is encrypted, which also closes "traffic between services isn't encrypted".
- An `AuthorizationPolicy` on the Go service would allow `token.TokenService/MintToken` only from the API's identity. A pod without that identity gets `RBAC: access denied`, even if a NetworkPolicy were missing or wrong, or the attacker sat in the same namespace.

I left it out on purpose, for two reasons:

1. **Complexity.** A mesh adds CRDs, proxy injection, its own control plane and a new layer to debug (probes, Prometheus scraping through the proxies, ServiceAccounts per workload, which I don't have yet: the pods use the default one with token mounting turned off). For one gRPC hop, NetworkPolicies close the immediate risk with nothing extra running.
2. **My laptop's RAM and CPU.** Docker Desktop has 8 GB, and the cluster already uses about 5–6 GB with the observability stack and Argo CD. Istio's defaults are heavy for that: `istiod` asks for 500m CPU and 2 GiB of memory, and every pod gets a sidecar that asks for 100m CPU and 128 MiB, so about 10 app and observability pods would reserve another 1 CPU and 1.25 GiB. Trimmed down, or in ambient mode (one `ztunnel` per node instead of a sidecar per pod), it's lighter, but it would still push the laptop and the GitHub runners close to their limits and slow every run. These are estimates; before adding it I'd measure with `kubectl top`.

Istio doesn't help Docker Compose either: there the original 2b plan (separate Docker networks) is still the fix.

If I add it later: Istio in ambient mode as one more Argo CD Application, a ServiceAccount per workload, `PeerAuthentication` `STRICT` for `token-service`, an `AuthorizationPolicy` for the Go service, and a check in `policy-check.sh` that a pod without the API's identity is refused.

## Step 3 – Callers have to authenticate

**Branch:** `step3-jwt-auth`

Every `POST /token` now needs `Authorization: Bearer <JWT>`. The check lives in `python-service/auth.py`. It verifies the signature (asymmetric algorithms only), the issuer and audience, that `exp`, `iat` and `sub` are present and the token hasn't expired (with 30 s of clock-skew leeway), and that the token has the `token:mint` scope. A missing or bad token gets 401, a missing scope gets 403, and if the identity provider's key endpoint is unreachable the API returns 503. If the JWT settings are missing, the API refuses to start. I deliberately didn't add a switch to turn auth off.

For dev and CI, there's no real identity provider, so `init-secrets.sh` also creates a local key pair. The API only gets the public key. `scripts/dev-token.sh` signs test tokens with the private key in a throwaway container, so the key never ends up in an image. In production, `JWT_JWKS_URL` points at the real identity provider instead.

Why these choices:

- **JWT rather than mTLS client certificates** (decision D1). It works with a standard identity provider through the OAuth2 client-credentials flow, and doesn't need certificate infrastructure yet.
- **Asymmetric algorithms only**, which rules out two classic attacks: `alg=none` (no signature at all), and HS256 key confusion, where an attacker signs with HMAC using the *public* key as the secret.
- **Failing closed**, so a missing setting can't accidentally leave the endpoint open.

**How I tested it.** There are 20 unit tests: expired, wrong audience, wrong issuer, missing claims, wrong signing key, `alg=none`, HS256 confusion, oversized token, missing scope, the leeway boundary, and bad config. In CI, a request with no token gets 401, a garbage token 401, the wrong scope 403, an expired token 401, and a valid token gets alice's token. Locally, the API refuses to start with `JWT_ISSUER` empty.

**Gotcha:** the expired-token check in CI first came back 200. My test token had expired only 10 seconds earlier, which is inside the 30-second leeway, so the API was right to accept it. The test was wrong. The unit tests hadn't caught it because they used a leeway of 0. I changed the test token to expire 2 minutes earlier, and added a unit test that pins both sides of the boundary. Lesson: test boundaries with the real setting, not a test-only value.

What JWT doesn't solve: it proves *who* is calling, not *which users* that caller is allowed to request tokens for. Per-client grants, below, close that.

## Later steps, in short

**Non-root containers.** Both images are multi-stage. Go runs from `distroless/static` as uid 65532 (no shell, so `token-server -healthcheck` checks itself); Python runs as uid 10001 and the app files stay owned by root. On Kubernetes every pod is non-root with a read-only root filesystem, no capabilities, no privilege escalation and the default seccomp profile, and the namespace enforces the `restricted` Pod Security level.

**Network isolation, on Kubernetes.** NetworkPolicies allow only the paths the app needs: API → Go service, API → Postgres, Go service → Redis, both → the collector, Prometheus → metrics. I proved the old hole first: a pod in another namespace minted a token straight from the Go service. After the policies, the same call times out, while the real API pod still mints (`deploy/kind/policy-check.sh`). With GitOps on, Argo CD restores a NetworkPolicy within a minute if someone deletes it by hand.

**QA review fixes.** A review of the whole repo found, among others: the API used the Postgres superuser; the email-masking regex took 3.4 s on a 64 KB value (quadratic), and the email field had no length limit; Redis had no memory cap and `/token` no rate limit; a Postgres outage returned 500 instead of 503. Fixed: the read-only `token_api` login, a 254-character limit and capped redaction (1 MB now takes milliseconds), `maxmemory 200mb` with `volatile-ttl`, a per-caller token bucket (429 with `Retry-After`), and 503 on database errors. Each fix has a unit test or a check in `smoke.sh`.

**Image supply chain.** I went through a container image standard and found the images were built well (multi-stage, non-root, distroless for Go) but nothing guaranteed that what ran was what CI had built and scanned. GitOps mode deployed images built on the laptop, by tag, and the Trivy scan only reported. Now:

- Base and third-party images are pinned by digest (`scripts/pin-images.sh`, a pre-commit hook fails on a tag-only image). The Python runtime image no longer has pip, setuptools or wheel, which were Trivy's two HIGH findings.
- Trivy fails the build on a fixable HIGH or CRITICAL finding. An exception needs an owner and an expiry date in `.trivyignore`.
- On main, CI builds each image once (amd64 + arm64), pushes it to GHCR, scans the pushed digest, then signs it with cosign (keyless, the workflow's GitHub identity) and attaches an SPDX SBOM and SLSA provenance. A second job commits the digests to `deploy/gitops/apps/images.yaml`; that commit is the deployment, and reverting it is the rollback.
- In GitOps mode Argo CD installs Kyverno. Its two policies refuse any pod in `token-service` whose images aren't ours and signed by main's CI, or pinned Postgres/Redis, all by digest.
- A nightly job rescans the deployed digests.

**How I tested it.** The `image-policy` CI job installs Kyverno and the policies on a small kind cluster and asks the API server (dry run) about six cases: the signed chart is admitted; our image by tag, a local build, Postgres by tag, a Deployment with a tag, and our signed image under a policy that expects a different signer are all refused, each by our policy. The kind job runs an image-pull drill: the API image is removed from both workers, a new pod goes to `ImagePullBackOff` while the other replica keeps serving, and `kind load` recovers it.

**What I didn't get to check here:** the first publish and the first policy test against real signatures happen on the first main build after this change. If the SBOM attestation check gives trouble, that validation in `signed-images.yaml` is the one to look at first.

**Per-client grants (review F-01, rated Critical).** Any caller with a valid `token:mint` JWT could get a token for any user. Now a table, `client_grants`, says which groups each client (the JWT's client id) may request tokens for, and the token carries only those groups' permissions. No row means no access, and deleting the row revokes it. A known user the client isn't granted gets 403; an unknown user still gets 404, which tells a trusted caller that the email exists. I kept that for debuggability; returning 403 for both would hide it.

**What Redis keeps (review F-02, F-10, F-11).** Redis used to hold the raw token as the key and only the email as the value, and the API always asked for a one-hour token. Now:

- The key is a SHA-256 of the token. Someone who reads Redis sees who has a token, but gets nothing they can present. A plain hash is enough because the token is 256 random bits.
- The value is a JSON record: email, permissions, the client that asked, and when.
- `ValidateToken` returns the permissions and the client, and answers "unavailable" when Redis is down instead of calling a good token invalid.
- The API no longer sends a lifetime, so the server default (15 minutes) applies, and the response says `expires_in`.
- The Go service refuses a mint without a client id or permissions, so nothing that reaches its port can create an anonymous or empty token.

Tokens minted before this change aren't found any more (they were stored under the raw key); they expired within the hour anyway.

**Audit events that got stuck (review F-04).** The worker's consumer name is its pod name, so when a pod died between receiving an event and acknowledging it, that event stayed pending for good. Each Go pod now also claims events that have been pending for a minute and processes them again; after 5 deliveries an event goes to the stream `token-events-dead` and `TokenEventsDeadLettered` fires. Delivery is at least once, so an event can be processed twice: audit consumers dedupe by `event_id`.

**How I tested it.**

- **Unit tests:** the token key never contains the token, the record round-trips and damaged records are refused, and client ids and permissions are validated.
- **CI on Compose:** alice's record has her email, the client and the permissions, its TTL is at most 900 s, and the raw token is not a key. research-portal gets alice (200) but not bob (403), a client with no grants gets 403, and an unknown user still gets 404.
- **Kind:** the same checks in `smoke.sh`, plus `ValidateToken` returning the client and permissions. `deploy/kind/audit-retry-drill.sh` hands two events to a "dead" consumer: one is processed again by a real pod, the other, marked as delivered 5 times, ends up in `token-events-dead`.
- **The grant query:** I ran it against a local Postgres 16 for every client and user combination, including a user in two groups where the client is granted only one, and ran the migration twice on an old database.

## Still open

- **In Docker Compose, any container on the network can call the Go service directly.** Closed on Kubernetes by NetworkPolicies; the 2b plan (separate Docker networks) would close it in Compose.
- **Traffic between services isn't encrypted, and the Go service trusts the network, not an identity.** mTLS fixes both: Istio (ambient mode) on Kubernetes, skipped for now for complexity and laptop resources (see 2b), or mTLS in the services themselves.
- **`/metrics` and `/docs` are on the public port, and the Compose file has no healthchecks.** CI still waits with `sleep 15`.
- **Grants are managed in SQL.** There's no admin API or audit trail for changing `client_grants`.
- **The email pseudonym in logs is an unkeyed hash.** Someone with a list of emails could reverse it; an HMAC with a secret key fixes that.
- **Secret rotation is manual.**

## Next

1. mTLS between the API and the Go service.
2. Compose hardening (healthchecks, read-only containers).

## Commands I keep reaching for

```bash
# fresh start
bash scripts/init-secrets.sh
docker compose up -d --build

# get a dev JWT and request a token
JWT=$(bash scripts/dev-token.sh)
curl -s -X POST http://localhost:8000/token \
  -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -d '{"user_email": "alice@example.com"}'

# how long a token has left (-1 would mean it never expires); Redis keys are hashes of the token
docker compose exec -T -e REDISCLI_AUTH="$(cat secrets/redis_password.txt)" \
  redis redis-cli TTL "token:$(printf '%s' '<token>' | shasum -a 256 | cut -d' ' -f1)"

# start each step from an up-to-date main
git checkout main && git pull && git checkout -b <step-branch>
```
