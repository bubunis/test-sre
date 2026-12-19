# Container images

How the two app images (`token-api`, `token-grpc`) are built, checked, published and deployed, and what to do when something goes wrong with one.

## From commit to cluster

1. **Pull request.** CI builds both images, runs the tests against them, and scans them with Trivy. A HIGH or CRITICAL vulnerability that has a fix fails the build. Nothing is pushed.
2. **Merge to main.** After every CI job has passed, `publish-images` builds each image once for amd64 and arm64 and pushes it to `ghcr.io/bubunis/token-issuance-service/<name>`. It then scans the pushed digest (both platforms), and only if that passes:
   - signs it with cosign, keyless: the signing certificate says "the `ci.yml` workflow on `refs/heads/main` of `bubunis/token-issuance-service`", and the signature is recorded in the public Sigstore log
   - attaches an SPDX SBOM (made by Syft) as a signed attestation
   - attaches SLSA build provenance (GitHub artifact attestation)
3. **Promote.** The `promote` job writes the two digests to `deploy/gitops/apps/images.yaml` and commits that to main as `github-actions[bot]`.
4. **Deploy.** Argo CD (GitOps mode) deploys exactly those digests. Kyverno checks every pod in the `token-service` namespace before it starts: our images must be referenced by digest, signed by main's CI and have the signed SBOM; Postgres and Redis must be pinned by digest. Anything else is refused.
5. **Every night,** `image-rescan.yml` scans the deployed digests again with the latest vulnerability data.

Plain mode (`./deploy/kind/up.sh` without `GITOPS=1`) is for development: it builds the images on your machine, loads them into kind and deploys them by tag, without Kyverno. So does GitOps mode with `IMAGE_SOURCE=local`, which is how CI tests a pull request's code through Argo CD.

## Where each rule is enforced

| Rule | Where |
| --- | --- |
| Base and third-party images pinned by digest | `scripts/pin-images.sh` writes the pins; a pre-commit hook (also in CI) fails on a tag-only image |
| Small runtime images, non-root | Dockerfiles: distroless for Go; slim Python without pip, setuptools or wheel; fixed uids |
| No secrets in the build context | `.dockerignore` in each service |
| No fixable HIGH/CRITICAL vulnerabilities | `scripts/scan-image.sh` in CI, before publishing and nightly; exceptions in `.trivyignore` |
| Every exception has an owner and an expiry | `.trivyignore` format, checked by a pre-commit hook; Trivy reports the finding again after the expiry |
| Built once, deployed by digest | `publish-images` and `promote` in `.github/workflows/ci.yml`; `images.yaml` |
| Only signed images from main run | Kyverno policies in `deploy/gitops/image-policy/`, tested by the `image-policy` CI job |
| SBOM and provenance for each image | `publish-images` (cosign attestation, `actions/attest`) |

## Everyday tasks

**Update a base image.** Dependabot opens weekly pull requests for the Dockerfiles and `docker-compose.yml` (tag and digest together). For the Postgres and Redis images in the Helm values, run `scripts/pin-images.sh`. It moves every pin to what its tag points to now. Review the diff and let CI test it.

**Accept a vulnerability for now.** Add a line to `.trivyignore`:

```
CVE-2026-12345 exp:2027-01-31 owner:bubunis  # only in a build tool, not reachable at runtime
```

Keep the expiry short (weeks, not years). When it passes, the scan fails again and someone has to look at it.

**Roll back.** Revert the bot's "Deploy images built from ..." commit on main, or set `images.yaml` to an earlier pair of digests from its history. Argo CD deploys it within a minute. A commit that only changes `images.yaml` doesn't start CI, so the rollback isn't overwritten by a new build. The old images are still signed, so Kyverno lets them run.

**Check an image yourself** (needs `cosign` and the GitHub CLI):

```bash
IMAGE=$(bash scripts/deployed-images.sh | head -1)
ID=https://github.com/bubunis/token-issuance-service/.github/workflows/ci.yml@refs/heads/main
cosign verify "$IMAGE" --certificate-identity "$ID" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
cosign verify-attestation --type spdxjson "$IMAGE" --certificate-identity "$ID" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com > /dev/null
gh attestation verify "oci://$IMAGE" --owner bubunis
```

## Runbook: a pod can't get its image

**What you see.** A pod stays in `ErrImagePull`, then `ImagePullBackOff` (Kubernetes retries with a growing delay, up to 5 minutes). With two replicas and zone spreading, the other replica keeps serving, so the API usually stays up and the `SLO` dashboard shows no errors. If every replica is affected, `/readyz` fails and the burn-rate alerts fire.

**Find the cause:**

```bash
kubectl -n token-service get pods
kubectl -n token-service describe pod <pod> | sed -n '/Events/,$p'
```

| The event says | Likely cause | Fix |
| --- | --- | --- |
| `not found` / `pull access denied` for `token-api:<tag>` | A local image (plain mode) isn't on the node any more: new node, node cleanup, `kind` recreated | `kind load docker-image token-api:<tag> token-grpc:<tag> --name token-service`, or re-run `./deploy/kind/up.sh` |
| `401` / `403` from `ghcr.io` | The package isn't public, or its visibility changed | Make the package public again (see one-time setup); private would need an image pull secret |
| `manifest unknown` for `ghcr.io/...@sha256:...` | The digest in `images.yaml` was deleted from GHCR | Roll back to a digest that exists, see above. Don't delete published versions that might still be deployed |
| timeout, `TLS handshake`, `no such host` | The node can't reach the registry | Check the node's network and DNS; `docker exec token-service-worker crictl pull <image>` |
| No pod at all, and Argo CD shows the sync failed with Kyverno's `denied the request` | The image isn't signed by main's CI, has no digest, or isn't allowed. Kyverno refuses the Deployment itself, so no pod is ever created | Deploy only digests from `images.yaml`. Find out how a different image got into git before allowing anything |

**Practise it.** `./deploy/kind/image-pull-drill.sh` removes the API image from the worker nodes and replaces one pod. With local images the new pod goes to `ImagePullBackOff` while the API keeps answering, and the script recovers with `kind load`. With registry images the node pulls the digest again. CI runs the drill on every kind run.

## One-time setup on GitHub

- **Make the two packages public**, after the first main build: GitHub → your profile → Packages → `token-issuance-service/token-api` (and `token-grpc`) → Package settings → Change visibility → Public. New GHCR packages start private, and the kind nodes and Kyverno pull without credentials.
- **Let the promote job push to main.** Settings → Actions → General → Workflow permissions doesn't need changing (the job asks for `contents: write` itself), but a branch protection rule or ruleset that requires pull requests on main blocks the bot's commit. If you add one, allow GitHub Actions to bypass it, or change `promote` to open a pull request instead.
- **Test the first signed images.** The promote commit doesn't start workflows, so once the packages are public, run Actions → Kubernetes (kind) → Run workflow on main. Its image-policy job then checks the real signatures; before that it skips the "signed images" cases.
- **Pull after merging.** Each main build adds the bot's commit, so update your local main (`git pull`) before you branch again.

## Known limits

- Publishing waits for the jobs in `ci.yml`, not for the kind workflow (`kubernetes.yml`), which runs separately. Both run on every pull request, so a change normally reaches main having passed both.
- Every push to main builds and promotes new images, even for a docs-only change; the builds aren't byte-for-byte reproducible, so the digests usually change.
- The SBOM describes the amd64 image. The arm64 image has the same packages, but its SBOM isn't attached separately.
- Kyverno runs one replica on the laptop and fails closed: while it restarts, no new pod can start in `token-service`. Production would run three.
- The policies name this repository (`bubunis/token-issuance-service`). A fork must change them, and `images.yaml`, to its own path.
- Signing uses the public Sigstore service, so the repository name and workflow appear in a public log. That's fine for a public repository.
- The CI tool images (Trivy, curl, grpcurl, gitleaks) are pinned by version, not digest. They never run in the cluster's app namespace.
