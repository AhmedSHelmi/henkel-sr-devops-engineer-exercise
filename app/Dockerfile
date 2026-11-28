# syntax=docker/dockerfile:1.7

# ---- Build stage -----------------------------------------------------------
# Pin by tag here for readability; in CI, Dependabot/Renovate can pin digests.
FROM golang:1.24-alpine AS build
WORKDIR /src

# Copy dependency manifests first so this layer is cached until they change.
COPY go.mod ./
RUN --mount=type=cache,target=/go/pkg/mod \
    go mod download

COPY . .

ARG VERSION=dev
# Static binary, stripped of debug info (-s -w) for a smaller image.
# Cache mounts keep module and build caches between builds without
# putting them in any image layer.
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=linux \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/app .

# ---- Runtime stage ---------------------------------------------------------
# distroless/static: no shell, no package manager, CA certs + tzdata only.
# The :nonroot tag runs as UID 65532 by default.
FROM gcr.io/distroless/static-debian12:nonroot

COPY --from=build /out/app /app

USER 65532:65532
EXPOSE 8080
ENV PORT=8080

# The binary probes itself, since there is no curl in the image.
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/app", "-healthcheck"]

ENTRYPOINT ["/app"]
