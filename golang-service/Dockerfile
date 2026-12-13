# ---- Stage 1: build a static binary ----
# Go 1.24 is out of support and its standard library has known vulnerabilities
# (govulncheck in CI). 1.26 = latest supported line; Dependabot proposes its patch releases.
# Runs on the build machine's CPU and cross-compiles for the target, so a
# multi-arch build (amd64 + arm64 in CI) doesn't need an emulated Go compiler.
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine@sha256:d8fb4fff81351d1107e8cf6e1e542e556dcb78bb55e70631c65813e4a4e685dd AS builder
ARG TARGETOS TARGETARCH

WORKDIR /src

# Dependencies first, so they're cached between builds
COPY go.mod go.sum ./
RUN go mod download

COPY . .

# Static binary, no debug symbols, no local paths baked in
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags="-s -w" -o /out/token-server .

# ---- Stage 2: minimal runtime ----
# distroless/static: no shell, no package manager, just the binary and CA certs
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab

COPY --from=builder /out/token-server /token-server

# Numeric non-root user (65532 = "nonroot"), so Kubernetes runAsNonRoot can verify it
USER 65532:65532

EXPOSE 50051 9090
ENTRYPOINT ["/token-server"]
